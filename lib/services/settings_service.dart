import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/song.dart';
import '../test_mode.dart';
import 'discord_presence.dart' show DiscordDefaults;
import 'sync_pairs.dart';

enum SortMode { recientes, titulo, artista, masEscuchadas }

extension SortModeLabel on SortMode {
  String get label => switch (this) {
    SortMode.recientes => 'Añadidas recientemente',
    SortMode.titulo => 'Título',
    SortMode.artista => 'Artista',
    SortMode.masEscuchadas => 'Más escuchadas',
  };
}

/// Persistent user preferences. Small and synchronous after [load].
class SettingsService extends ChangeNotifier implements SyncStore {
  late SharedPreferences _prefs;

  Future<void> load() async {
    // The automatic tester keeps its preferences apart from the real ones.
    if (sondaTestMode) SharedPreferences.setPrefix('flutter.prueba.');
    _prefs = await SharedPreferences.getInstance();
  }

  /// Master volume 0.0-1.0 applied on top of the system volume.
  double get masterVolume => _prefs.getDouble('masterVolume') ?? 0.7;
  set masterVolume(double v) =>
      _set(() => _prefs.setDouble('masterVolume', v.clamp(0.0, 1.0)));

  /// Animated logo on start-up (max 3 s).
  bool get splashEnabled => _prefs.getBool('splash') ?? true;
  set splashEnabled(bool v) => _set(() => _prefs.setBool('splash', v));

  /// Play a snippet of one of the user's songs during the start-up animation.
  bool get splashSound => _prefs.getBool('splashSound') ?? true;
  set splashSound(bool v) => _set(() => _prefs.setBool('splashSound', v));

  /// Crossfade length in seconds (0 = off, songs play back to back).
  double get crossfadeSeconds => _prefs.getDouble('crossfade') ?? 6;
  set crossfadeSeconds(double v) =>
      _set(() => _prefs.setDouble('crossfade', v));

  /// Also crossfade when the user skips manually.
  bool get crossfadeOnSkip => _prefs.getBool('crossfadeOnSkip') ?? false;
  set crossfadeOnSkip(bool v) =>
      _set(() => _prefs.setBool('crossfadeOnSkip', v));

  /// Whole app tinted with the current song's colors.
  bool get dynamicTheme => _prefs.getBool('dynamicTheme') ?? true;
  set dynamicTheme(bool v) => _set(() => _prefs.setBool('dynamicTheme', v));

  SongStyle get defaultStyle =>
      SongStyle.values
          .where((s) => s.name == _prefs.getString('defaultStyle'))
          .firstOrNull ??
      SongStyle.vibrante;
  set defaultStyle(SongStyle v) =>
      _set(() => _prefs.setString('defaultStyle', v.name));

  ThemeMode get themeMode =>
      ThemeMode.values
          .where((m) => m.name == _prefs.getString('themeMode'))
          .firstOrNull ??
      ThemeMode.dark;
  set themeMode(ThemeMode v) =>
      _set(() => _prefs.setString('themeMode', v.name));

  /// Animated background on the player screen (turn off to save battery).
  bool get animatedBackground => _prefs.getBool('animatedBg') ?? true;
  set animatedBackground(bool v) => _set(() => _prefs.setBool('animatedBg', v));

  /// The video behind the menus at its full resolution. Off, it is drawn
  /// smaller (same look under the blur, much less work for the PC).
  bool get backdropHighRes => _prefs.getBool('backdropHighRes') ?? false;
  set backdropHighRes(bool v) =>
      _set(() => _prefs.setBool('backdropHighRes', v));

  /// How much the video behind the menus is blurred (0 = sharp).
  static const defaultBackdropBlur = 9.0;
  static const maxBackdropBlur = 30.0;
  double get backdropBlur =>
      _prefs.getDouble('backdropBlur') ?? defaultBackdropBlur;
  set backdropBlur(double v) => _set(
    () => _prefs.setDouble('backdropBlur', v.clamp(0.0, maxBackdropBlur)),
  );

  /// Light mode: 'auto' (on for phones and PCs with little memory), 'on'
  /// or 'off'. Removes the background video, blurs and most animation.
  String get liteMode => _prefs.getString('liteMode') ?? 'auto';
  set liteMode(String v) => _set(() => _prefs.setString('liteMode', v));

  /// Android only: skip silent parts.
  bool get skipSilence => _prefs.getBool('skipSilence') ?? false;
  set skipSilence(bool v) => _set(() => _prefs.setBool('skipSilence', v));

  /// Android only: the music goes on when another app plays sound (a video
  /// in TikTok, YouTube…), instead of pausing. Calls still pause it.
  bool get mixWithOthers => _prefs.getBool('mixWithOthers') ?? true;
  set mixWithOthers(bool v) => _set(() => _prefs.setBool('mixWithOthers', v));

  SortMode get sortMode =>
      SortMode.values
          .where((m) => m.name == _prefs.getString('sortMode'))
          .firstOrNull ??
      SortMode.recientes;
  set sortMode(SortMode v) => _set(() => _prefs.setString('sortMode', v.name));

  /// Repeat mode of the queue: 'none', 'all' (default: the queue starts
  /// again when it ends) or 'one'. Remembered between launches.
  String get repeatMode => _prefs.getString('repeatMode') ?? 'all';
  set repeatMode(String v) => _prefs.setString('repeatMode', v);

  // Session restore (not notified, written frequently).
  List<String> get lastQueue => _prefs.getStringList('lastQueue') ?? const [];
  int get lastIndex => _prefs.getInt('lastIndex') ?? 0;
  int get lastPositionMs => _prefs.getInt('lastPos') ?? 0;
  Future<void> saveSession(List<String> ids, int index, int posMs) async {
    await _prefs.setStringList('lastQueue', ids);
    await _prefs.setInt('lastIndex', index);
    await _prefs.setInt('lastPos', posMs);
  }

  // ---- Sound ----------------------------------------------------------

  /// Level every song to the same loudness (measured when analysed).
  bool get normalizeVolume => _prefs.getBool('normalize') ?? true;
  set normalizeVolume(bool v) => _set(() => _prefs.setBool('normalize', v));

  /// With «Volumen uniforme»: the songs of an album heard in a row keep
  /// their differences (the ballad stays softer than the song before it).
  bool get normalizeAlbums => _prefs.getBool('normalizeAlbums') ?? true;
  set normalizeAlbums(bool v) =>
      _set(() => _prefs.setBool('normalizeAlbums', v));

  /// Windows: WASAPI exclusive mode (the sound card for Sonda alone).
  bool get exclusiveAudio => _prefs.getBool('exclusiveAudio') ?? false;
  set exclusiveAudio(bool v) => _set(() => _prefs.setBool('exclusiveAudio', v));

  bool get eqEnabled => _prefs.getBool('eqOn') ?? false;
  set eqEnabled(bool v) => _set(() => _prefs.setBool('eqOn', v));

  /// Gain in dB of each equalizer band (see SoundService.bands).
  List<double> get eqGains {
    final raw = _prefs.getStringList('eqGains') ?? const [];
    final g = raw.map((e) => double.tryParse(e) ?? 0.0).toList();
    while (g.length < 5) {
      g.add(0);
    }
    return g.take(5).toList();
  }

  set eqGains(List<double> g) => _set(
    () => _prefs.setStringList(
      'eqGains',
      g.map((e) => e.toStringAsFixed(1)).toList(),
    ),
  );

  String get eqPreset => _prefs.getString('eqPreset') ?? 'Plano';
  set eqPreset(String v) => _set(() => _prefs.setString('eqPreset', v));

  /// Realce: gives back the top end a compressed file lost (see SoundService).
  bool get realceOn => _prefs.getBool('realceOn') ?? false;
  set realceOn(bool v) => _set(() => _prefs.setBool('realceOn', v));
  double get realceAmount => _prefs.getDouble('realceAmount') ?? 0.6;
  set realceAmount(double v) =>
      _set(() => _prefs.setDouble('realceAmount', v.clamp(0.0, 1.0)));

  /// Each output (speaker, headphones, Bluetooth, the car) keeps its own
  /// equalizer, Realce and 360°.
  bool get soundByOutput => _prefs.getBool('soundByOutput') ?? true;
  set soundByOutput(bool v) => _set(() => _prefs.setBool('soundByOutput', v));

  Map<String, dynamic> _soundProfiles() {
    try {
      final raw = _prefs.getString('soundProfiles');
      return raw == null ? {} : jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  Map<String, dynamic>? soundProfile(String output) =>
      _soundProfiles()[output] as Map<String, dynamic>?;

  /// Saved quietly (it follows every slider move; nothing to redraw).
  void setSoundProfile(String output, Map<String, dynamic> p) {
    final all = _soundProfiles()..[output] = p;
    _prefs.setString('soundProfiles', jsonEncode(all));
  }

  /// Sonido 360°: virtual speakers around the listener (headphones).
  bool get spaceOn => _prefs.getBool('spaceOn') ?? false;
  set spaceOn(bool v) => _set(() => _prefs.setBool('spaceOn', v));
  double get spaceAmount => _prefs.getDouble('spaceAmount') ?? 0.5;
  set spaceAmount(double v) =>
      _set(() => _prefs.setDouble('spaceAmount', v.clamp(0.0, 1.0)));

  // ---- Desktop --------------------------------------------------------

  /// Closing the window keeps playing from the tray icon.
  bool get closeToTray => _prefs.getBool('closeToTray') ?? true;
  set closeToTray(bool v) => _set(() => _prefs.setBool('closeToTray', v));

  /// Last window position/size: [x, y, width, height].
  List<double>? get windowBounds {
    final raw = _prefs.getStringList('windowBounds');
    if (raw == null || raw.length != 4) return null;
    final v = raw.map(double.tryParse).toList();
    return v.contains(null) ? null : v.cast<double>();
  }

  set windowBounds(List<double>? b) => b == null
      ? _prefs.remove('windowBounds')
      : _prefs.setStringList(
          'windowBounds',
          b.map((e) => e.toStringAsFixed(0)).toList(),
        );

  /// Where the mini player or the floating lyrics ([mode]) was left.
  Offset? compactPosition(String mode) {
    final raw = _prefs.getStringList('compact.$mode');
    if (raw == null || raw.length != 2) return null;
    final x = double.tryParse(raw[0]);
    final y = double.tryParse(raw[1]);
    if (x == null || y == null || x.abs() > 20000 || y.abs() > 20000) {
      return null;
    }
    return Offset(x, y);
  }

  void setCompactPosition(String mode, Offset p) => _prefs.setStringList(
    'compact.$mode',
    [p.dx.toStringAsFixed(0), p.dy.toStringAsFixed(0)],
  );

  /// Show in Discord what is playing ("Escuchando …").
  bool get discordPresence => _prefs.getBool('discordPresence') ?? false;
  set discordPresence(bool v) =>
      _set(() => _prefs.setBool('discordPresence', v));

  /// The Application ID of the "Sonda" app made in Discord's developer
  /// portal (it is what Discord shows as the name, and is not secret).
  String get discordAppId =>
      _prefs.getString('discordAppId') ?? DiscordDefaults.appId;
  set discordAppId(String v) => _set(
    () => v.trim().isEmpty
        ? _prefs.remove('discordAppId')
        : _prefs.setString('discordAppId', v.trim()),
  );

  // ---- Phone ----------------------------------------------------------

  /// Offer to import new songs that appear in the Downloads folder.
  bool get watchDownloads => _prefs.getBool('watchDownloads') ?? true;
  set watchDownloads(bool v) => _set(() => _prefs.setBool('watchDownloads', v));

  /// Files the user already dismissed from the Downloads banner.
  List<String> get ignoredDownloads =>
      _prefs.getStringList('ignoredDownloads') ?? const [];
  set ignoredDownloads(List<String> v) =>
      _prefs.setStringList('ignoredDownloads', v.take(500).toList());

  // ---- Misc -----------------------------------------------------------

  /// App version the "what's new" dialog was last shown for.
  /// Whisper model used on PC for automatic lyrics ('base' or 'small').
  String get whisperModel => _prefs.getString('whisperModel') ?? 'small';
  set whisperModel(String v) => _set(() => _prefs.setString('whisperModel', v));

  /// Model that splits voice and music for the fusion ('rapida' or
  /// 'calidad'); empty: the platform's default.
  String get separationModel => _prefs.getString('separationModel') ?? '';
  set separationModel(String v) =>
      _set(() => _prefs.setString('separationModel', v));

  /// Windows: Demucs on the graphics card when there is one (DirectML),
  /// several times faster; the processor if it cannot.
  bool get separationGpu => _prefs.getBool('separationGpu') ?? true;
  set separationGpu(bool v) => _set(() => _prefs.setBool('separationGpu', v));

  /// Videos already tried for an automatic cover (ids).
  List<String> get videoCoverTried =>
      _prefs.getStringList('videoCoverTried') ?? const [];
  set videoCoverTried(List<String> v) =>
      _prefs.setStringList('videoCoverTried', v.take(2000).toList());

  /// Last playback errors with their technical detail (newest first), so a
  /// failure can be explained even after the app was restarted.
  List<String> get playbackErrors =>
      _prefs.getStringList('playbackErrors') ?? const [];
  set playbackErrors(List<String> v) =>
      _set(() => _prefs.setStringList('playbackErrors', v.take(15).toList()));

  /// PC: the taskbar/window icon follows the music.
  bool get animatedTaskbarIcon => _prefs.getBool('animatedTaskbarIcon') ?? true;
  set animatedTaskbarIcon(bool v) =>
      _set(() => _prefs.setBool('animatedTaskbarIcon', v));

  /// Version of the one-time tag clean-up already applied to the library.
  int get tagsCleanedVersion => _prefs.getInt('tagsCleaned') ?? 0;
  set tagsCleanedVersion(int v) => _prefs.setInt('tagsCleaned', v);

  /// Automatic covers already cut again with the smart square (v1.7);
  /// 'done' once all of them are.
  List<String> get coversRecut =>
      _prefs.getStringList('coversRecut') ?? const [];
  set coversRecut(List<String> v) =>
      _prefs.setStringList('coversRecut', v.take(5000).toList());

  /// Groups of copies the user said are not the same song
  /// ([DuplicateGroup.key]).
  List<String> get ignoredDuplicates =>
      _prefs.getStringList('ignoredDuplicates') ?? const [];
  set ignoredDuplicates(List<String> v) =>
      _prefs.setStringList('ignoredDuplicates', v.take(2000).toList());

  /// MusicBrainz: fill in album, year, genre and cover of new songs by
  /// itself when there is internet (on the phone, only on wifi).
  bool get autoOnlineTags => _prefs.getBool('autoOnlineTags') ?? true;
  set autoOnlineTags(bool v) => _set(() => _prefs.setBool('autoOnlineTags', v));

  /// Songs already looked up in MusicBrainz (found or not): never again
  /// by themselves.
  List<String> get onlineTagsTried =>
      _prefs.getStringList('onlineTagsTried') ?? const [];
  set onlineTagsTried(List<String> v) => _prefs.setStringList(
    'onlineTagsTried',
    v.length > 20000 ? v.sublist(v.length - 20000) : v,
  );

  /// The big cover moves with the music; videos loop their best 8 s.
  bool get livingCovers => _prefs.getBool('livingCovers') ?? true;
  set livingCovers(bool v) => _set(() => _prefs.setBool('livingCovers', v));

  /// This device's id for the Wi-Fi sync (made the first time).
  @override
  String get syncDeviceId {
    var id = _prefs.getString('syncDeviceId');
    if (id == null) {
      id = randomHex(8);
      _prefs.setString('syncDeviceId', id);
    }
    return id;
  }

  /// Devices paired by one sync with their code.
  @override
  List<SyncPair> get syncPairs => [
    for (final raw in _prefs.getStringList('syncPairs') ?? const <String>[])
      ?_pair(raw),
  ];
  @override
  set syncPairs(List<SyncPair> v) => _set(
    () => _prefs.setStringList('syncPairs', [
      for (final pair in v) jsonEncode(pair.toJson()),
    ]),
  );

  static SyncPair? _pair(String raw) {
    try {
      return SyncPair.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  bool get autoSync => _prefs.getBool('autoSync') ?? true;
  set autoSync(bool v) => _set(() => _prefs.setBool('autoSync', v));

  /// GitHub key (read-only, this repository only) for the updates. Never
  /// shown again in full, never sent anywhere but api.github.com.
  String get githubToken => _prefs.getString('githubToken') ?? '';
  set githubToken(String v) => _set(
    () => v.trim().isEmpty
        ? _prefs.remove('githubToken')
        : _prefs.setString('githubToken', v.trim()),
  );

  /// Look for a new version by itself (at most twice a day).
  bool get updateCheck => _prefs.getBool('updateCheck') ?? true;
  set updateCheck(bool v) => _set(() => _prefs.setBool('updateCheck', v));

  /// When the last unexpected close already shown to the user happened
  /// (Android, see CrashReport), so it is told only once.
  int get lastCloseSeen => _prefs.getInt('lastCloseSeen') ?? 0;
  set lastCloseSeen(int v) => _prefs.setInt('lastCloseSeen', v);

  int get lastUpdateCheck => _prefs.getInt('lastUpdateCheck') ?? 0;
  set lastUpdateCheck(int v) => _prefs.setInt('lastUpdateCheck', v);

  String? get lastSeenVersion => _prefs.getString('lastSeenVersion');
  set lastSeenVersion(String v) => _prefs.setString('lastSeenVersion', v);

  void _set(Future<bool> Function() write) {
    write();
    notifyListeners();
  }
}
