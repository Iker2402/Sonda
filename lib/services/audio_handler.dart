import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../models/song.dart';
import 'car_browser.dart';
import 'sound_service.dart';
import 'library_service.dart';
import 'power.dart';
import 'settings_service.dart';
import 'spectrum.dart';

/// Playback engine.
///
/// Uses two [AudioPlayer]s so the end of one song can overlap the start of the
/// next (crossfade). Only the "active" player drives the notification /
/// lock-screen state. audio_service keeps the process alive in the background
/// with a foreground service on Android.
class MusicHandler extends BaseAudioHandler with SeekHandler {
  MusicHandler(this.library, this.settings, this.sound) {
    for (var i = 0; i < _players.length; i++) {
      _listen(i);
    }
    library.onSongRemoved = _onSongRemoved;
    library.onSpectrumReady = (s) {
      if (currentSong.value?.id == s.id) {
        _loadSpectrum(s);
        _applyVolumeNow(); // loudness is known now
        sound.setCurrentSong(s); // and where the file was cut (Realce)
      }
    };
    currentSong.addListener(() => sound.setCurrentSong(currentSong.value));
    library.onCoverChanged = (s) {
      if (currentSong.value?.id == s.id) refreshCurrent();
    };
    playbackState.add(
      playbackState.value.copyWith(
        repeatMode:
            AudioServiceRepeatMode.values
                .where((m) => m.name == settings.repeatMode)
                .firstOrNull ??
            AudioServiceRepeatMode.all,
      ),
    );
    settings.addListener(_applySettings);
    _applySettings();
    // Album loudness is worked out again when the library changes.
    library.addListener(_albumLoudness.clear);
    // The boost reached the sound chain: the volume follows it.
    sound.addListener(_applyVolumeNow);
    Power.instance.addListener(_wakeTicker);
    _initSession();
  }

  final LibraryService library;
  final SettingsService settings;
  final SoundService sound;

  // The sound chain (equalizer, Realce, 360°) is inside each native player
  // (see SoundService), so the players need nothing special here.
  late final List<AudioPlayer> _players = [_newPlayer(), _newPlayer()];
  final List<List<StreamSubscription<dynamic>>> _subs = [[], []];
  int _active = 0;
  AudioPlayer get _player => _players[_active];

  List<Song> _original = [];
  List<Song> _songs = [];
  int _index = -1;

  bool _fading = false;
  AudioPlayer? _fadingFrom;
  Timer? _fadeTimer;
  int _loadToken = 0;

  Timer? _sleepTimer;
  DateTime? sleepAt;
  bool sleepAtEndOfSong = false;

  Timer? _sessionSaveTimer;

  /// UI-friendly notifiers.
  final ValueNotifier<Song?> currentSong = ValueNotifier(null);
  final ValueNotifier<List<Song>> queueSongs = ValueNotifier(const []);
  final ValueNotifier<String?> lastError = ValueNotifier(null);
  final ValueNotifier<int> sleepTick = ValueNotifier(0);

  /// Pre-computed spectrum of the current song (null until analysed).
  final ValueNotifier<SpectrumData?> spectrum = ValueNotifier(null);
  final Map<String, SpectrumData> _spectrumCache = {};

  Future<void> _loadSpectrum(Song s) async {
    final cached = _spectrumCache[s.id];
    if (cached != null) {
      spectrum.value = cached;
      return;
    }
    final path = library.spectrumPath(s);
    if (path == null) {
      spectrum.value = null;
      return;
    }
    final data = await SpectrumData.load(path);
    if (currentSong.value?.id != s.id) return;
    if (data != null) {
      if (_spectrumCache.length > 12) {
        _spectrumCache.remove(_spectrumCache.keys.first);
      }
      _spectrumCache[s.id] = data;
    }
    spectrum.value = data;
  }

  /// Band levels (0..1) of the current song at its current position.
  /// Leaves [out] at zero when nothing is playing or not analysed yet.
  void currentBands(Float32List out) {
    final d = spectrum.value;
    if (d == null || !_player.playing) {
      out.fillRange(0, out.length, 0);
      return;
    }
    d.bandsAt(_player.position, out);
  }

  /// Overall loudness (0..1, relative to the song's loudest moment) of the
  /// current song at its current position; 0 when paused or not analysed.
  double currentLevel() {
    final d = spectrum.value;
    if (d == null || !_player.playing) return 0;
    return d.levelAt(_player.position);
  }

  /// Starts [song] at [at] with a short fade-in and queues the rest of
  /// [others] after it, so the music simply carries on after the splash.
  Future<void> startFromSplash(
    Song song,
    Duration at,
    List<Song> others,
  ) async {
    final rest = List.of(others)..removeWhere((s) => s.id == song.id);
    rest.shuffle();
    _original = [song, ...rest];
    _songs = List.of(_original);
    _index = 0;
    _setShuffleFlag(false);
    _publishQueue();
    await _playIndex(0, startAt: at, fadeInMs: 500);
  }

  int get currentIndex => _index;

  static const _loadTimeout = Duration(seconds: 15);

  /// Loudness every song is levelled to when "volumen uniforme" is on.
  static const targetLoudnessDb = -16.0;

  /// Automatic level correction for [s] in dB (0 when unknown or disabled).
  ///
  /// Songs of the same album heard one after another share one correction
  /// (the album's), so the album keeps the differences its artist gave it.
  double normalizationDb(Song? s) {
    if (!settings.normalizeVolume || s == null) return 0;
    var l = s.loudnessDb;
    if (l == null || l <= SpectrumData.silentDb + 1) return 0;
    if (settings.normalizeAlbums && _albumRunIds.contains(s.id)) {
      l = _albumLoudnessDb(s) ?? l;
    }
    return (targetLoudnessDb - l).clamp(-15.0, 12.0);
  }

  // ---------------------------------------------------- album loudness

  /// The same album: same album name and artist (ignoring case).
  static String? albumKey(Song? s) {
    final a = s?.album.trim().toLowerCase() ?? '';
    if (a.isEmpty) return null;
    return '${s!.artist.trim().toLowerCase()}|$a';
  }

  /// Songs of the queue next to another song of their album.
  Set<String> _albumRunIds = const {};

  /// Loudness of each album (energy average of its analysed songs).
  final Map<String, double> _albumLoudness = {};

  double? _albumLoudnessDb(Song s) {
    final key = albumKey(s);
    if (key == null) return null;
    if (_albumLoudness.isEmpty) {
      final sums = <String, (double, int)>{};
      for (final x in library.allSongs) {
        final k = albumKey(x);
        final l = x.loudnessDb;
        if (k == null || l == null || l <= SpectrumData.silentDb + 1) continue;
        final (sum, n) = sums[k] ?? (0.0, 0);
        sums[k] = (sum + pow(10, l / 10), n + 1);
      }
      sums.forEach((k, v) {
        if (v.$2 >= 2) _albumLoudness[k] = 10 * log(v.$1 / v.$2) / ln10;
      });
      // Remember that this was worked out, even with no album at all.
      _albumLoudness.putIfAbsent('', () => 0);
    }
    return _albumLoudness[key];
  }

  Set<String> _findAlbumRuns() {
    final ids = <String>{};
    for (var i = 0; i + 1 < _songs.length; i++) {
      final k = albumKey(_songs[i]);
      if (k != null && k == albumKey(_songs[i + 1])) {
        ids
          ..add(_songs[i].id)
          ..add(_songs[i + 1].id);
      }
    }
    return ids;
  }

  /// Linear volume [s] should play at, before any limit: master volume x
  /// per-song volume x automatic levelling. Above 1 for quiet songs.
  double _wantedLevel(Song? s) {
    final norm = pow(10, normalizationDb(s) / 20).toDouble();
    return settings.masterVolume * (s?.gain ?? 1.0) * norm;
  }

  /// What the player's volume cannot give (it stops at 100 %), in dB.
  double _boostFor(Song? s) {
    final w = _wantedLevel(s);
    return w > 1 ? min(12.0, 20 * log(w) / ln10) : 0.0;
  }

  Song? _fadeFromSong;

  /// Asks the sound chain for the boost the current song needs. During a
  /// crossfade both songs go through it, so it takes the smaller one.
  void _updateBoost() {
    var db = _boostFor(currentSong.value);
    final from = _fadeFromSong;
    if (_fading && from != null) db = min(db, _boostFor(from));
    sound.setBoostDb(db);
  }

  /// Effective player volume for a song:
  /// master volume x per-song volume x automatic levelling.
  ///
  /// Quiet songs ask for more than 100 %: the rest comes from the sound
  /// chain's boost ([SoundService.appliedBoostDb]), so here the volume is
  /// lowered by what the chain already adds.
  double _gainFor(Song? s) {
    final boost = pow(10, sound.appliedBoostDb / 20).toDouble();
    return (_wantedLevel(s) / boost * _sleepFactor).clamp(0.0, 1.0);
  }

  void setNormalize(bool on) {
    settings.normalizeVolume = on;
    _applyVolumeNow();
  }

  /// Live master volume change (persisted by settings).
  void setMasterVolume(double v) {
    settings.masterVolume = v;
    _applyVolumeNow();
  }

  /// Live per-song volume change (persisted in the library).
  void setSongGain(Song s, double g) {
    s.gain = g.clamp(0.0, 1.0);
    library.update(s);
    if (currentSong.value?.id == s.id) _applyVolumeNow();
  }

  void _applyVolumeNow() {
    _updateBoost();
    if (_fading) return; // the fade timer applies the new gain on its next tick
    _player.setVolume(_gainFor(currentSong.value));
  }

  bool get shuffleOn =>
      playbackState.value.shuffleMode == AudioServiceShuffleMode.all;
  AudioServiceRepeatMode get repeatMode => playbackState.value.repeatMode;
  Duration get position => _player.position;
  Duration? get duration => _player.duration;
  bool get playing => _player.playing;
  double get speed => _player.speed;

  /// Position updates (4 per second) that follow whichever player is active.
  /// Shared by all widgets and paused when nothing listens. It only ticks
  /// while music plays and the app is on screen: paused, minimised or with
  /// the screen off it waits without waking the processor, and it sends
  /// one update when something changes (seek, play, another song).
  late final Stream<Duration> positionTicker = _tick().asBroadcastStream(
    onListen: (sub) => sub.resume(),
    onCancel: (sub) => sub.pause(),
  );

  Completer<void>? _tickerWake;

  void _wakeTicker() {
    final c = _tickerWake;
    _tickerWake = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  Stream<Duration> _tick() async* {
    while (true) {
      yield _player.position;
      final wake = (_tickerWake ??= Completer<void>()).future;
      if (_player.playing && Power.instance.visible) {
        await Future.any([
          wake,
          Future<void>.delayed(const Duration(milliseconds: 250)),
        ]);
      } else {
        await wake;
      }
    }
  }

  // ------------------------------------------------------------- setup

  /// On Android, Sonda itself decides when to ask for audio focus and what
  /// other apps' sound does to the music (see «Other apps' sound» below).
  static AudioPlayer _newPlayer() => AudioPlayer(
    handleInterruptions: !Platform.isAndroid,
    handleAudioSessionActivation: !Platform.isAndroid,
  );

  Future<void> _initSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      if (Platform.isAndroid) {
        _session = session;
        session.interruptionEventStream.listen(_onInterruption);
        // Unplugged headphones and calls come from Sonda's own watcher
        // (AudioWatch.kt): Android only tells the app that holds audio
        // focus, and with «Seguir sonando con otras apps» Sonda holds none.
        const MethodChannel('sonda/audio').setMethodCallHandler((call) async {
          switch (call.method) {
            case 'noisy':
              // Headphones unplugged / Bluetooth disconnected: pause.
              if (_player.playing) await pause();
            case 'call':
              _onCall(call.arguments == true);
          }
        });
        _applyFocusMode();
      } else {
        // Headphones unplugged / Bluetooth disconnected: pause, like Spotify.
        session.becomingNoisyEventStream.listen((_) => pause());
      }
    } catch (e) {
      debugPrint('Audio session error: $e');
    }
  }

  // ---------------------------------------------------- other apps' sound

  /// Android only, once the audio session is ready.
  AudioSession? _session;
  bool _hasFocus = false;

  /// Paused by a call (or, holding audio focus, by a voice message or the
  /// like): the music plays again when it ends.
  bool _interrupted = false;
  bool _inCall = false;

  /// «Seguir sonando con otras apps»: Sonda never asks for audio focus, so
  /// a video in another app neither pauses it nor is paused by it, and
  /// Android 12+ does not fade it out when that app starts (it only does
  /// that to the app that holds the focus).
  bool get _mixing => settings.mixWithOthers;

  /// The music started: asks for audio focus (other apps pause), unless it
  /// plays alongside them.
  Future<void> _takeFocus() async {
    final s = _session;
    if (s == null || _mixing || _hasFocus) return;
    _hasFocus = true;
    var ok = false;
    try {
      ok = await s.setActive(true);
    } catch (e) {
      debugPrint('Audio focus error: $e');
    }
    if (!ok) {
      // Android refuses it during a call: no music then, as always.
      _hasFocus = false;
      if (_player.playing) await pause();
    }
  }

  /// The setting may have changed: gives the focus back, or takes it if
  /// the music is playing.
  void _applyFocusMode() {
    final s = _session;
    if (s == null) return;
    if (_mixing) {
      if (!_hasFocus) return;
      _hasFocus = false;
      s.setActive(false).catchError((_) => false);
    } else if (_player.playing) {
      unawaited(_takeFocus());
    }
  }

  /// Another app's sound while Sonda holds audio focus (so only without
  /// «Seguir sonando con otras apps»): what just_audio used to do.
  void _onInterruption(AudioInterruptionEvent e) {
    if (_mixing) return;
    if (e.begin) {
      switch (e.type) {
        case AudioInterruptionType.duck:
          // Android lowers the music itself (navigation, a notification).
          _interrupted = false;
        case AudioInterruptionType.pause:
          // A call, a voice message…: back when it ends.
          if (_player.playing) {
            unawaited(pause());
            _interrupted = true;
          }
        case AudioInterruptionType.unknown:
          // Another app took the sound for good. Android takes the focus
          // away (audio_session gives it up).
          _hasFocus = false;
          _interrupted = false;
          if (_player.playing) unawaited(pause());
      }
    } else {
      if (e.type == AudioInterruptionType.pause && _interrupted) {
        unawaited(play());
      }
      _interrupted = false;
    }
  }

  /// A phone or video call starts or ends (from AudioWatch). Only needed
  /// without audio focus: with it, Android already pauses the music.
  void _onCall(bool inCall) {
    if (inCall == _inCall) return;
    _inCall = inCall;
    if (!_mixing) return;
    if (inCall) {
      if (_player.playing) {
        unawaited(pause());
        _interrupted = true;
      }
    } else {
      if (_interrupted) unawaited(play());
      _interrupted = false;
    }
  }

  void _applySettings() {
    _applyFocusMode();
    _scheduleCrossfade();
    _syncGapless();
    if (!kIsWeb && Platform.isAndroid) {
      for (final p in _players) {
        p.setSkipSilenceEnabled(settings.skipSilence).catchError((_) {});
      }
    }
  }

  void _listen(int i) {
    final p = _players[i];
    // Events from a player that was replaced (see _recreatePlayers) are
    // ignored.
    bool current() => i == _active && identical(_players[i], p);
    _subs[i] = [
      p.playbackEventStream.listen(
        (_) {
          if (!current()) return;
          _broadcast();
          _wakeTicker();
          _scheduleCrossfade();
        },
        onError: (Object e, StackTrace st) {
          if (current()) _handleError(e, startAt: p.position);
        },
      ),
      p.playingStream.listen((playing) {
        if (!current()) return;
        if (playing) {
          // Playing again (also by hand): nothing left to resume later.
          _interrupted = false;
          unawaited(_takeFocus());
        }
        _broadcast();
        _wakeTicker();
        _scheduleCrossfade();
      }),
      p.processingStateStream.listen((state) {
        if (!current()) return;
        if (state == ProcessingState.ready) {
          // The song really started: the error streak is over.
          _failStreak = 0;
          _retriedSongId = null;
        }
        if (state == ProcessingState.completed && !_fading) {
          _onCompleted();
        }
      }),
      p.currentIndexStream.listen((ci) {
        if (current()) _onPlayerIndex(p, ci);
      }),
      p.durationStream.listen((d) {
        if (!current() || d == null || _engineAhead(p)) return;
        _scheduleCrossfade();
        _syncGapless();
        final s = currentSong.value;
        if (s != null) {
          library.setDuration(s, d);
          final item = mediaItem.value;
          if (item != null && item.duration != d) {
            mediaItem.add(item.copyWith(duration: d));
          }
        }
      }),
    ];
  }

  /// Throws both native players away and makes new ones. Cures a player
  /// the phone left in a broken state (a decoder or audio effect that was
  /// taken away), which would otherwise fail every song until the app is
  /// closed completely.
  Future<void> _recreatePlayers() async {
    _completeFadeNow();
    _forgetGapless();
    _playingTag = null;
    final speed = _player.speed;
    final old = List.of(_players);
    for (var i = 0; i < _players.length; i++) {
      for (final sub in _subs[i]) {
        unawaited(sub.cancel());
      }
      _players[i] = _newPlayer();
      _listen(i);
    }
    _applySettings();
    for (final p in _players) {
      unawaited(p.setSpeed(speed).catchError((_) {}));
    }
    for (final p in old) {
      unawaited(p.dispose().catchError((_) {}));
    }
  }

  // ------------------------------------------------------------- public API

  /// Plays [songs] starting at [start], in their order.
  ///
  /// With [shuffle] it is «Mezclar»: the songs change places (a new random
  /// order every time, which is also the order shown in the queue) and the
  /// first one of the new order starts. If [start] points at a song, that
  /// one goes first and the rest are mixed. [loop] makes the queue start again
  /// when it ends (playlists), even if repetition was switched off.
  Future<void> playSongs(
    List<Song> songs, {
    int start = 0,
    bool? shuffle,
    bool loop = false,
  }) async {
    if (songs.isEmpty) return;
    if (loop && repeatMode == AudioServiceRepeatMode.none) {
      await setRepeatMode(AudioServiceRepeatMode.all);
    }
    _original = List.of(songs);
    final wantShuffle = shuffle ?? false;
    if (wantShuffle && start == 0) {
      _songs = _mixed(songs);
      _index = 0;
    } else if (wantShuffle) {
      final first = songs[start.clamp(0, songs.length - 1)];
      final rest = List.of(songs)..remove(first);
      rest.shuffle();
      _songs = [first, ...rest];
      _index = 0;
    } else {
      _songs = List.of(songs);
      _index = start.clamp(0, songs.length - 1);
    }
    _setShuffleFlag(wantShuffle);
    _publishQueue();
    await _playIndex(_index);
  }

  void playNext(Song s) {
    if (_songs.isEmpty) {
      playSongs([s]);
      return;
    }
    _songs.insert(_index + 1, s);
    _original.add(s);
    _publishQueue();
  }

  void addToQueue(Song s) {
    if (_songs.isEmpty) {
      playSongs([s]);
      return;
    }
    _songs.add(s);
    _original.add(s);
    _publishQueue();
  }

  void removeFromQueueAt(int i) {
    if (i < 0 || i >= _songs.length || i == _index) return;
    final s = _songs.removeAt(i);
    _original.remove(s);
    if (i < _index) _index--;
    _publishQueue();
    _broadcast();
  }

  void moveQueueItem(int from, int to) {
    final s = _songs.removeAt(from);
    _songs.insert(to, s);
    final current = currentSong.value;
    if (current != null) _index = _songs.indexOf(current);
    _publishQueue();
    _broadcast();
  }

  Future<void> togglePlay() => _player.playing ? pause() : play();

  Future<void> cycleRepeat() {
    final next = switch (repeatMode) {
      AudioServiceRepeatMode.none => AudioServiceRepeatMode.all,
      AudioServiceRepeatMode.all => AudioServiceRepeatMode.one,
      _ => AudioServiceRepeatMode.none,
    };
    return setRepeatMode(next);
  }

  /// All of [songs] in a new random order. It never starts with the song
  /// that is on, so mixing again always sounds like a change.
  List<Song> _mixed(List<Song> songs) {
    final mixed = List.of(songs)..shuffle();
    final now = currentSong.value;
    if (mixed.length > 1 && mixed.first.id == now?.id) {
      mixed.add(mixed.removeAt(0));
    }
    return mixed;
  }

  /// «Mezclar» in the player: every song of the queue goes to a new place
  /// (a different order each time it is pressed, the song that was on
  /// included) and the first one of the new order plays.
  Future<void> mixQueue() async {
    if (_original.isEmpty) return;
    _songs = _mixed(_original);
    _index = 0;
    _setShuffleFlag(true);
    _publishQueue();
    await _playIndex(0);
  }

  /// Back to the order the songs had before mixing; the song on goes on.
  void unmixQueue() {
    final current = currentSong.value;
    _songs = List.of(_original);
    _index = current != null ? _songs.indexOf(current) : -1;
    _setShuffleFlag(false);
    _publishQueue();
    _broadcast();
  }

  /// Sleep timer. [d] null cancels. [endOfSong] pauses when the current song ends.
  ///
  /// The music does not stop dead: over the last part of the time (a third
  /// of it, from 10 s up to 5 minutes) the volume goes down little by
  /// little, so falling asleep is not interrupted by a sudden silence.
  void setSleepTimer(Duration? d, {bool endOfSong = false}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    sleepAt = null;
    sleepAtEndOfSong = endOfSong;
    if (_sleepFactor != 1) {
      _sleepFactor = 1;
      _applyVolumeNow();
    }
    if (d != null) {
      sleepAt = DateTime.now().add(d);
      _sleepTimer = Timer(d, _sleepNow);
      final ms = (d.inMilliseconds / 3).clamp(10000, 300000).round();
      sleepFade = Duration(milliseconds: min(ms, d.inMilliseconds));
      final startIn = d - sleepFade;
      _sleepFadeTimer = Timer(startIn, _startSleepFade);
    }
    sleepTick.value++;
    // «Al acabar la canción» must not run into the next one.
    _syncGapless();
  }

  /// How long the volume takes to go down before the timer stops it.
  Duration sleepFade = Duration.zero;
  Timer? _sleepFadeTimer;

  /// Volume multiplier while the sleep timer fades out (1 = untouched).
  double _sleepFactor = 1;

  void _startSleepFade() {
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = Timer.periodic(const Duration(milliseconds: 500), (t) {
      final end = sleepAt;
      if (end == null) {
        t.cancel();
        return;
      }
      final left = end.difference(DateTime.now()).inMilliseconds;
      final x = (left / max(1, sleepFade.inMilliseconds)).clamp(0.0, 1.0);
      // Gentle at first, a smooth slope to silence at the end.
      _sleepFactor = x * x * (3 - 2 * x);
      _applyVolumeNow();
    });
  }

  Future<void> _sleepNow() async {
    _sleepTimer = null;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    sleepAt = null;
    sleepAtEndOfSong = false;
    sleepTick.value++;
    _completeFadeNow();
    final p = _player;
    _sleepFactor = 0;
    await p.setVolume(0);
    await p.pause();
    _sleepFactor = 1;
    await p.setVolume(_gainFor(currentSong.value));
  }

  // ------------------------------------------------------------- AudioHandler overrides

  @override
  Future<void> play() async {
    if (_index < 0) {
      if (_songs.isNotEmpty) await _playIndex(0);
      return;
    }
    if (_player.processingState == ProcessingState.idle) {
      await _playIndex(_index, startAt: _player.position, countPlay: false);
      return;
    }
    unawaited(_player.play());
  }

  @override
  Future<void> pause() async {
    _completeFadeNow();
    await _player.pause();
    _saveSession();
  }

  @override
  Future<void> stop() async {
    _completeFadeNow();
    _saveSession();
    for (final p in _players) {
      await p.stop();
    }
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) async {
    _completeFadeNow();
    await _player.seek(position);
  }

  @override
  Future<void> skipToNext() async {
    final next = _nextIndex(auto: false);
    if (next == null) return;
    if (settings.crossfadeOnSkip && _crossfadeAllowed && _player.playing) {
      await _crossfadeTo(next, seconds: min(3.0, settings.crossfadeSeconds));
    } else {
      await _playIndex(next);
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (_player.position > const Duration(seconds: 3) || _index <= 0) {
      if (_index <= 0 &&
          repeatMode == AudioServiceRepeatMode.all &&
          _songs.length > 1 &&
          _player.position <= const Duration(seconds: 3)) {
        await _playIndex(_songs.length - 1);
      } else {
        await seek(Duration.zero);
      }
      return;
    }
    await _playIndex(_index - 1);
  }

  // ------------------------------------------------- Android Auto, voice

  late final CarBrowser _car = CarBrowser(library);

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async => _car.children(parentMediaId, current: currentSong.value);

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async => _car.item(mediaId);

  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async => _car.search(query);

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    final what = _car.toPlay(mediaId);
    if (what == null) return;
    await playSongs(what.songs, start: what.start, shuffle: what.shuffle);
  }

  /// «Ok Google, pon … en Sonda».
  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final what = _car.fromVoice(query);
    if (what == null) return;
    await playSongs(what.songs, start: what.start, shuffle: what.shuffle);
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    if (index < 0 || index >= _songs.length) return;
    await _playIndex(index);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    playbackState.add(playbackState.value.copyWith(repeatMode: repeatMode));
    settings.repeatMode = repeatMode.name;
    _syncGapless();
  }

  /// The shuffle button of the notification, the lock screen or the car.
  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    if (shuffleMode == AudioServiceShuffleMode.none) {
      unmixQueue();
    } else {
      await mixQueue();
    }
  }

  @override
  Future<void> setSpeed(double speed) async {
    for (final p in _players) {
      await p.setSpeed(speed);
    }
    _broadcast();
    _scheduleCrossfade();
  }

  @override
  Future<void> onTaskRemoved() async {
    // Swiping the app away from recents keeps music playing, like Spotify.
    // If nothing is playing, release everything.
    if (!_player.playing) await stop();
  }

  // ------------------------------------------------------------- internals

  void _setShuffleFlag(bool on) {
    playbackState.add(
      playbackState.value.copyWith(
        shuffleMode: on
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
      ),
    );
  }

  int? _nextIndex({required bool auto}) {
    if (_songs.isEmpty) return null;
    if (auto && repeatMode == AudioServiceRepeatMode.one) return _index;
    if (_index + 1 < _songs.length) return _index + 1;
    if (repeatMode != AudioServiceRepeatMode.none) return 0;
    return null;
  }

  AudioSource _sourceFor(Song s) => AudioSource.file(library.musicPath(s));

  Future<void> _playIndex(
    int i, {
    Duration? startAt,
    bool autoplay = true,
    bool countPlay = true,
    int fadeInMs = 0,
  }) async {
    if (i < 0 || i >= _songs.length) return;
    _completeFadeNow();
    _forgetGapless();
    _playingTag = null;
    final token = ++_loadToken;
    _index = i;
    final song = _songs[i];
    _onTrackChanged(song, countPlay: countPlay);
    final other = _players[1 - _active];
    if (other.processingState != ProcessingState.idle) unawaited(other.stop());
    try {
      await _player.setVolume(fadeInMs > 0 ? 0 : _gainFor(song));
      // A damaged file can leave the engine waiting forever: give up after
      // a while and treat it as an error (fresh players, then skip).
      await _player
          .setAudioSource(_sourceFor(song), initialPosition: startAt)
          .timeout(_loadTimeout);
      if (token != _loadToken) return;
      lastError.value = null;
      if (autoplay) unawaited(_player.play());
      _syncGapless();
      if (fadeInMs > 0) {
        final p = _player;
        final sw = Stopwatch()..start();
        Timer.periodic(const Duration(milliseconds: 40), (t) {
          final x = (sw.elapsedMilliseconds / fadeInMs).clamp(0.0, 1.0);
          if (token != _loadToken || _fading) {
            t.cancel();
            return;
          }
          p.setVolume(_gainFor(song) * x);
          if (x >= 1) t.cancel();
        });
      }
    } on PlayerInterruptedException {
      // A newer request replaced this one.
    } catch (e) {
      if (token != _loadToken) return;
      _handleError(e, autoplay: autoplay, startAt: startAt);
    }
  }

  // ------------------------------------------------------------ gapless

  /// Crossfade on, and possible: the PC's exclusive mode lets only one
  /// player use the sound card, so songs follow each other with no gap.
  bool get _crossfadeAllowed =>
      settings.crossfadeSeconds > 0 && !sound.exclusive;

  /// The next song, already waiting inside the playing engine (by its tag)
  /// so it starts on the exact sample the current one ends: no gap, no
  /// click, like a live album or a DJ mix should sound.
  String? _gaplessTag;
  String? _gaplessSongId;
  int _gaplessSerial = 0;
  Future<void> _gaplessOps = Future.value();

  void _forgetGapless() {
    _gaplessTag = null;
    _gaplessSongId = null;
  }

  /// The tag of the engine's item that is playing now: null for a song
  /// loaded on its own (always the first item), the queued tag after a
  /// change with no gap. The engine's own index can lag behind the list on
  /// the phone (ExoPlayer tells it later), so the list is read by tags.
  String? _playingTag;

  /// The engine's state, for the automatic tester's error messages.
  @visibleForTesting
  String get engineDebug {
    final p = _player;
    List<String?> tags;
    try {
      tags = [for (final s in p.sequence) s.tag as String?];
    } catch (_) {
      tags = const [];
    }
    return 'cancion=${currentSong.value?.title} indice=${p.currentIndex} '
        'lista=$tags sonando=$_playingTag siguiente=$_gaplessTag '
        'estado=${p.processingState.name} pos=${p.position.inMilliseconds} '
        'play=${p.playing}';
  }

  /// Where the playing item is in [p]'s list.
  int _playingPos(AudioPlayer p) {
    final tag = _playingTag;
    if (tag == null) return 0;
    try {
      final i = p.sequence.indexWhere((s) => s.tag == tag);
      if (i >= 0) return i;
    } catch (_) {}
    return p.currentIndex ?? 0;
  }

  /// The song that should follow the current one with no gap, if any:
  /// every song with the crossfade off; with it on, the next song of the
  /// same album (an album flows on with no fade) and songs too short to
  /// fade.
  int? _gaplessTarget() {
    if (_index < 0 || _index >= _songs.length || sleepAtEndOfSong) return null;
    final next = _nextIndex(auto: true);
    if (next == null) return null;
    if (!_crossfadeAllowed) return next;
    final key = albumKey(_songs[_index]);
    if (key != null && next != _index && key == albumKey(_songs[next])) {
      return next;
    }
    final d = _player.duration;
    if (d != null && d.inMilliseconds < settings.crossfadeSeconds * 3000) {
      return next;
    }
    return null;
  }

  /// Puts the right next song inside the playing engine (or takes it out),
  /// after anything that changes what comes next: queue, repetition,
  /// sleep timer, settings, a new song.
  void _syncGapless() {
    _gaplessOps = _gaplessOps
        .then((_) => _doSyncGapless())
        .catchError((Object e) => debugPrint('Gapless: $e'));
  }

  Future<void> _doSyncGapless() async {
    final p = _player;
    // Still loading: _playIndex asks again once the song is in.
    if (_fading ||
        p.processingState == ProcessingState.idle ||
        p.processingState == ProcessingState.loading) {
      return;
    }
    // A song loaded while this waits (quick taps on «Mezclar», next, a
    // crossfade) brings its own sync: this one stops, so it never touches
    // the new song's list.
    final load = _loadToken;
    final want = _gaplessTarget();
    final wantId = want == null ? null : _songs[want].id;
    final count = p.audioSources.length;
    final cur = _playingPos(p);
    final queued = count > cur + 1;
    if (queued && wantId != null && wantId == _gaplessSongId) return;
    if (!queued && wantId == null) return;
    if (queued) {
      _forgetGapless();
      await p.removeAudioSourceRange(cur + 1, count);
      if (load != _loadToken) return;
    }
    if (want == null || !identical(p, _player) || _fading) {
      _scheduleCrossfade(); // back to a normal crossfade, if it is on
      return;
    }
    final tag = 'siguiente-${++_gaplessSerial}';
    _gaplessTag = tag;
    _gaplessSongId = wantId;
    await p.addAudioSource(
      AudioSource.file(library.musicPath(_songs[want]), tag: tag),
    );
    _crossfadeTimer?.cancel();
    _scheduleStallGuard();
  }

  /// Safety net for the queued song. When it arrives after the engine has
  /// already read the whole current song (ExoPlayer reads a few seconds
  /// ahead, so a very short song, or a moment the app was busy), the
  /// engine can stay at the very end of the current song instead of going
  /// on. Then it is moved on by hand: a short gap instead of silence.
  Timer? _stallTimer;

  void _scheduleStallGuard() {
    _stallTimer?.cancel();
    _stallTimer = null;
    final p = _player;
    final d = p.duration;
    if (_gaplessTag == null || !p.playing || d == null || _fading) return;
    final speed = p.speed <= 0 ? 1.0 : p.speed;
    final left = max(0, (d - p.position).inMilliseconds);
    final tag = _playingTag;
    _stallTimer = Timer(_ms(left / speed + 600), () {
      _stallTimer = null;
      if (!identical(p, _player) ||
          _playingTag != tag ||
          _gaplessTag == null ||
          !p.playing ||
          _fading) {
        return;
      }
      final dur = p.duration;
      if (dur == null || p.position < dur - const Duration(milliseconds: 150)) {
        _scheduleStallGuard(); // still playing it (paused a while, slower)
        return;
      }
      final next = _playingPos(p) + 1;
      if (next < p.audioSources.length) {
        debugPrint('Gapless: the engine stayed at the end; moving on');
        unawaited(p.seek(Duration.zero, index: next));
      }
    });
  }

  /// The engine moved to another item of its list: if it is the queued
  /// song, the queue moves on with it (with no gap in the sound).
  void _onPlayerIndex(AudioPlayer p, int? ci) {
    final tag = _gaplessTag;
    if (ci == null || tag == null) return;
    final List<IndexedAudioSource> seq;
    try {
      seq = p.sequence;
    } catch (_) {
      return;
    }
    if (ci >= seq.length || seq[ci].tag != tag) return;
    final id = _gaplessSongId;
    _forgetGapless();
    _playingTag = tag;
    var idx = _nextIndex(auto: true) ?? -1;
    if (idx < 0 || _songs[idx].id != id) {
      idx = _songs.indexWhere((s) => s.id == id);
    }
    if (idx < 0) return;
    _index = idx;
    final song = _songs[idx];
    _onTrackChanged(song);
    _player.setVolume(_gainFor(song));
    // The songs already played stay in the engine's list (a few bytes
    // each; it starts again with the next song picked by hand). Taking
    // them out moved every index, and the engine tells its index a moment
    // later than the list changes: an old index then pointed at the
    // queued song and the queue jumped one song ahead.
    _syncGapless();
  }

  /// True for a moment after the engine moved to the queued song and
  /// before the queue follows (see [_onPlayerIndex]): its events belong to
  /// the next song, not to [currentSong].
  bool _engineAhead(AudioPlayer p) {
    final tag = _gaplessTag;
    final ci = p.currentIndex;
    if (tag == null || ci == null) return false;
    try {
      final seq = p.sequence;
      return ci < seq.length && seq[ci].tag == tag;
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------- smart crossfade

  /// Where the current song's music really ends (before a silent tail or
  /// the inaudible end of a fade-out): the crossfade starts from there.
  Duration? _musicalEnd() {
    final d = _player.duration;
    final end = spectrum.value?.musicalEnd;
    if (d == null) return null;
    return end != null && end < d ? end : d;
  }

  Future<SpectrumData?> _spectrumOf(Song s) async {
    final cached = _spectrumCache[s.id];
    if (cached != null) return cached;
    final path = library.spectrumPath(s);
    if (path == null) return null;
    try {
      return await SpectrumData.load(path);
    } catch (_) {
      return null;
    }
  }

  /// PC exclusive mode: lets go of the sound card while the music is not
  /// playing, so another player (a video, a Fusion preview) can use it.
  /// The music picks up where it was on the next play.
  Future<void> releaseExclusiveDevice() async {
    if (!sound.exclusive || _player.playing) return;
    _completeFadeNow();
    _saveSession();
    for (final p in _players) {
      await p.stop();
    }
  }

  /// One timer for the moment the crossfade has to start, instead of
  /// checking the position several times a second for the whole song.
  /// Rescheduled on every play, pause, seek, song or speed change.
  Timer? _crossfadeTimer;

  void _scheduleCrossfade() {
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _scheduleStallGuard();
    if (_fading || !_player.playing || !_crossfadeAllowed) return;
    if (_gaplessTag != null) return; // the next one follows with no gap
    final cf = settings.crossfadeSeconds;
    final d = _musicalEnd();
    if (d == null || d.inMilliseconds < cf * 3000) return;
    final untilFade = d - _player.position - _ms(cf * 1000);
    final speed = _player.speed <= 0 ? 1.0 : _player.speed;
    _crossfadeTimer = Timer(
      untilFade <= Duration.zero
          ? Duration.zero
          : _ms(untilFade.inMilliseconds / speed),
      () {
        _crossfadeTimer = null;
        _maybeStartCrossfade(_player.position);
      },
    );
  }

  static Duration _ms(num ms) => Duration(milliseconds: ms.round());

  void _maybeStartCrossfade(Duration pos) {
    if (_fading || !_player.playing || !_crossfadeAllowed) return;
    if (_gaplessTag != null) return;
    final cf = settings.crossfadeSeconds;
    final d = _musicalEnd();
    if (d == null || d.inMilliseconds < cf * 3000) return; // too short to fade
    final remaining = d - pos;
    // The timer fired a little early (or the position lags): try again.
    if (remaining > _ms(cf * 1000 + 40)) {
      _scheduleCrossfade();
      return;
    }
    if (sleepAtEndOfSong) return; // let it end and stop
    final next = _nextIndex(auto: true);
    if (next == null) return;
    _crossfadeTo(next, seconds: remaining.inMilliseconds / 1000);
  }

  Future<void> _crossfadeTo(int i, {required double seconds}) async {
    if (_fading) _completeFadeNow();
    _fading = true;
    _forgetGapless();
    _playingTag = null;
    final token = ++_loadToken;
    final from = _player;
    final toIdx = 1 - _active;
    final to = _players[toIdx];
    final song = _songs[i];
    final fromSong = currentSong.value;
    try {
      // Smart crossfade: a song that opens with silence comes in where its
      // music starts, so the mix has no hole.
      final startAt = (await _spectrumOf(song))?.musicalStart;
      await to.setVolume(0);
      await to.setSpeed(from.speed);
      await to
          .setAudioSource(_sourceFor(song), initialPosition: startAt)
          .timeout(_loadTimeout);
    } catch (e) {
      _fading = false;
      if (token == _loadToken && e is! PlayerInterruptedException) {
        debugPrint('Crossfade load failed: $e');
      }
      return;
    }
    if (token != _loadToken) {
      _fading = false;
      return;
    }
    _fadingFrom = from;
    _fadeFromSong = fromSong;
    _active = toIdx;
    _index = i;
    _onTrackChanged(song);
    unawaited(to.play());

    final totalMs = max(300, (seconds * 1000).round());
    final sw = Stopwatch()..start();
    _fadeTimer?.cancel();
    _fadeTimer = Timer.periodic(const Duration(milliseconds: 50), (t) {
      final x = (sw.elapsedMilliseconds / totalMs).clamp(0.0, 1.0);
      // Equal-power curve: perceived loudness stays constant during the mix.
      from.setVolume(cos(x * pi / 2) * _gainFor(fromSong));
      to.setVolume(sin(x * pi / 2) * _gainFor(song));
      if (x >= 1) _completeFadeNow();
    });
    _broadcast();
  }

  void _completeFadeNow() {
    if (!_fading) return;
    _fadeTimer?.cancel();
    _fadeTimer = null;
    final from = _fadingFrom;
    _fadingFrom = null;
    _fading = false;
    _fadeFromSong = null;
    if (from != null && from != _player) {
      from.stop();
    }
    _updateBoost();
    _player.setVolume(_gainFor(currentSong.value));
    _scheduleCrossfade();
    _syncGapless();
  }

  void _onCompleted() {
    if (sleepAtEndOfSong) {
      sleepAtEndOfSong = false;
      sleepTick.value++;
      _player.pause();
      _player.seek(Duration.zero);
      return;
    }
    final next = _nextIndex(auto: true);
    if (next == null) {
      _player.pause();
      _player.seek(Duration.zero);
      return;
    }
    _playIndex(next);
  }

  void _onTrackChanged(Song song, {bool countPlay = true}) {
    currentSong.value = song;
    _updateBoost();
    _wakeTicker();
    spectrum.value = _spectrumCache[song.id];
    _loadSpectrum(song);
    if (countPlay) library.markPlayed(song);
    final cover = library.coverPath(song);
    mediaItem.add(
      MediaItem(
        id: song.id,
        title: song.title,
        artist: song.artist,
        album: song.album.isEmpty ? null : song.album,
        duration: song.durationMs > 0 ? song.duration : null,
        artUri: cover != null ? Uri.file(cover) : null,
      ),
    );
    _broadcast();
    _saveSession();
  }

  /// Refresh the notification after the user edits the current song.
  void refreshCurrent() {
    final s = currentSong.value;
    if (s == null) return;
    final cover = library.coverPath(s);
    final item = mediaItem.value;
    if (item == null) return;
    mediaItem.add(
      item.copyWith(
        title: s.title,
        artist: s.artist,
        album: s.album,
        artUri: cover != null ? Uri.file(cover) : null,
      ),
    );
    currentSong.value = null;
    currentSong.value = s;
  }

  void _publishQueue() {
    final runs = _findAlbumRuns();
    final id = currentSong.value?.id;
    final changed =
        id != null && runs.contains(id) != _albumRunIds.contains(id);
    _albumRunIds = runs;
    if (changed) _applyVolumeNow();
    _syncGapless();
    queueSongs.value = List.unmodifiable(_songs);
    queue.add(
      _songs
          .map((s) => MediaItem(id: s.id, title: s.title, artist: s.artist))
          .toList(growable: false),
    );
  }

  /// Technical detail of the last failure, for the "Detalles" button.
  final ValueNotifier<String?> lastErrorDetail = ValueNotifier(null);

  int _errorToken = -1;
  String? _retriedSongId;
  int _failStreak = 0;

  void _handleError(Object e, {bool autoplay = true, Duration? startAt}) {
    // just_audio may report one failure twice (thrown and as an event).
    if (_errorToken == _loadToken) return;
    _errorToken = _loadToken;
    final s = currentSong.value;
    final idx = _index;
    debugPrint('Playback error: $e');
    _recordError(s, e);

    // PC: a song that fails with Realce or the 360° on gets them switched
    // off (for this session) and is tried again.
    final effectsOff = sound.playbackFailed();
    // First failure of this song: make fresh players and try once more.
    if (s != null && (effectsOff || _retriedSongId != s.id) && idx >= 0) {
      _retriedSongId = s.id;
      Future<void>(() async {
        await _recreatePlayers();
        if (_index != idx || currentSong.value?.id != s.id) return;
        await _playIndex(
          idx,
          startAt: startAt,
          autoplay: autoplay,
          countPlay: false,
        );
      });
      return;
    }

    _failStreak++;
    lastError.value = null;
    lastError.value = 'No se pudo reproducir "${s?.title ?? 'la canción'}"';
    // Skip broken files automatically instead of getting stuck, but do not
    // run through the whole queue if nothing can play right now.
    if (_failStreak >= 3) return;
    final next = _nextIndex(auto: false);
    if (next != null && next != _index) {
      Future<void>.delayed(
        const Duration(milliseconds: 500),
        () => _playIndex(next, autoplay: autoplay),
      );
    }
  }

  /// Keeps the error with its technical detail (also across restarts).
  void _recordError(Song? s, Object e) {
    final detail = switch (e) {
      PlayerException(:final code, :final message) =>
        'PlayerException $code: ${message ?? ''}',
      PlatformException(:final code, :final message) =>
        'PlatformException $code: ${message ?? ''}',
      _ => e.toString(),
    };
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final when =
        '${now.year}-${two(now.month)}-${two(now.day)} '
        '${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
    final file = s == null ? '' : ' (${s.fileName.split('.').last})';
    final line =
        '$when · ${s?.title ?? '?'}$file · '
        '${detail.length > 400 ? detail.substring(0, 400) : detail}';
    lastErrorDetail.value = line;
    settings.playbackErrors = [line, ...settings.playbackErrors];
  }

  void _onSongRemoved(String id) {
    final current = currentSong.value;
    final wasPlaying = _player.playing;
    _original.removeWhere((s) => s.id == id);
    final wasCurrent = current?.id == id;
    final firstIdx = _songs.indexWhere((s) => s.id == id);
    if (firstIdx < 0) return;
    // The same song can be in the queue more than once (Reproducir a
    // continuación): every copy goes, and the current index follows.
    var before = 0;
    for (var i = 0; i < _index && i < _songs.length; i++) {
      if (_songs[i].id == id) before++;
    }
    _songs.removeWhere((s) => s.id == id);
    if (wasCurrent) {
      _completeFadeNow();
      for (final p in _players) {
        p.stop();
      }
      if (_songs.isEmpty) {
        _index = -1;
        currentSong.value = null;
        mediaItem.add(null);
      } else {
        // Whatever came after it plays next, and keeps playing if the
        // music was playing (read before stopping the players).
        _playIndex(
          (_index - before).clamp(0, _songs.length - 1),
          autoplay: wasPlaying,
        );
      }
    } else {
      _index -= before;
    }
    _publishQueue();
    _broadcast();
  }

  static const _stateMap = {
    ProcessingState.idle: AudioProcessingState.idle,
    ProcessingState.loading: AudioProcessingState.loading,
    ProcessingState.buffering: AudioProcessingState.buffering,
    ProcessingState.ready: AudioProcessingState.ready,
    ProcessingState.completed: AudioProcessingState.completed,
  };

  void _broadcast() {
    final p = _player;
    playbackState.add(
      playbackState.value.copyWith(
        controls: [
          MediaControl.skipToPrevious,
          if (p.playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: _index < 0
            ? AudioProcessingState.idle
            : _stateMap[p.processingState]!,
        playing: p.playing,
        updatePosition: p.position,
        bufferedPosition: p.bufferedPosition,
        speed: p.speed,
        queueIndex: _index < 0 ? null : _index,
      ),
    );
  }

  // ------------------------------------------------------------- session restore

  void _saveSession() {
    _sessionSaveTimer?.cancel();
    _sessionSaveTimer = Timer(const Duration(seconds: 1), saveSessionNow);
  }

  /// Writes the queue and position immediately (used when quitting on PC).
  Future<void> saveSessionNow() async {
    _sessionSaveTimer?.cancel();
    await settings.saveSession(
      _songs.map((s) => s.id).toList(),
      _index,
      _player.position.inMilliseconds,
    );
  }

  /// Restores the last queue (paused) so the app opens where you left it.
  Future<void> restoreSession() async {
    final songs = settings.lastQueue
        .map(library.byId)
        .whereType<Song>()
        .toList();
    if (songs.isEmpty) return;
    _original = List.of(songs);
    _songs = List.of(songs);
    final idx = settings.lastIndex.clamp(0, songs.length - 1);
    _publishQueue();
    await _playIndex(
      idx,
      startAt: Duration(milliseconds: settings.lastPositionMs),
      autoplay: false,
      countPlay: false,
    );
  }

  Future<void> disposeAll() async {
    for (final p in _players) {
      await p.dispose();
    }
  }
}
