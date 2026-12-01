import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/song.dart';
import 'mpv_tuning.dart';
import 'settings_service.dart';

/// Sonda's sound chain, the same on every platform:
///
///   equalizer -> Realce -> Sonido 360° -> limiter
///
///  - Android: SondaDsp (Java, inside ExoPlayer's audio sink, see
///    packages/just_audio), configured through the "sonda/dsp" channel.
///  - Windows/Linux: an ffmpeg filter graph inside libmpv (`af=lavfi`), built
///    to compute exactly what SondaDsp computes (same equalizer formulas,
///    same Realce, same 360° filters).
///
/// With everything off the music is not touched at all.
class SoundService extends ChangeNotifier {
  SoundService(this.settings);

  final SettingsService settings;

  /// Centre frequency (Hz) of each band, low to high.
  static const bands = [60.0, 230.0, 910.0, 3600.0, 14000.0];
  static const widths = [1.0, 1.2, 1.2, 1.2, 1.0]; // octaves
  static const labels = ['60', '230', '910', '3,6k', '14k'];
  static const minDb = -12.0;
  static const maxDb = 12.0;

  static const presets = <String, List<double>>{
    'Plano': [0, 0, 0, 0, 0],
    'Graves': [6, 4, 0, 0, 1],
    'Voz': [-2, 0, 3, 4, 1],
    'Agudos': [0, 0, 1, 4, 6],
    'Rock': [5, 3, -1, 2, 4],
    'Pop': [-1, 2, 4, 2, -1],
    'Electrónica': [5, 3, 0, 2, 5],
    'Acústica': [3, 1, 1, 2, 3],
    'Noche': [-3, -1, 2, 1, -2],
  };

  /// Realce's strength at 100 % (SondaDsp.REALCE_GAIN).
  static const realceGain = 4.0;

  /// Above this the file is not cut and Realce has nothing to give back.
  static const fullBandHz = 19000;

  static const limiterCeiling = 0.966;

  static const _channel = MethodChannel('sonda/dsp');

  bool get enabled => settings.eqEnabled;
  List<double> get gains => settings.eqGains;
  String get preset => settings.eqPreset;
  bool get realceOn => settings.realceOn;
  double get realceAmount => settings.realceAmount;
  bool get spaceOn => settings.spaceOn;
  double get spaceAmount => settings.spaceAmount;

  /// PC: whether this libmpv can run Realce and the 360°. `null` until
  /// checked (the first time one of them is switched on). Mac and iPhone:
  /// never, their libmpv only has the equalizer among ffmpeg's filters.
  bool? get effectsAvailable => Platform.isAndroid
      ? true
      : _apple
      ? false
      : (_mpvStyle == null ? null : _mpvStyle != '');

  static bool get _apple => Platform.isMacOS || Platform.isIOS;

  bool get eqActive => enabled && gains.any((g) => g.abs() >= 0.05);

  /// PC: Realce and the 360° were switched off after a song failed with them.
  bool get effectsBlocked => _disabledAfterError;

  /// The equalizer's boosts are partly paid back with a lower input level,
  /// so the limiter only has to catch the peaks.
  double get preampDb {
    if (!eqActive) return 0;
    final top = gains.reduce(max);
    return top > 0 ? -0.5 * top : 0;
  }

  /// «Volumen uniforme» for quiet songs: the player's volume cannot go
  /// above 100 %, so what a quiet song still lacks is added here, before
  /// the limiter (which keeps the peaks from distorting).
  double _boostDb = 0;
  double _appliedBoostDb = 0;

  /// The boost really in the sound chain now (0 where the chain cannot do
  /// it: a PC whose libmpv lacks the filters).
  double get appliedBoostDb => _appliedBoostDb;

  bool get _boostPossible =>
      Platform.isAndroid ||
      (!_apple && _mpvStyle != null && _mpvStyle != '' && !_disabledAfterError);

  /// Asks for [db] of boost (0..12). Applied right away, not debounced: it
  /// changes with the song.
  void setBoostDb(double db) {
    final v = (db.clamp(0.0, 12.0) * 4).round() / 4; // 0.25 dB steps
    if ((v - _boostDb).abs() < 0.01) return;
    _boostDb = v;
    unawaited(_apply());
  }

  Song? _song;

  /// Realce works above the point where the current song's file was cut.
  void setCurrentSong(Song? s) {
    final before = _realceHzFor(_song);
    _song = s;
    if (realceOn && _realceHzFor(s) != before) _scheduleApply();
  }

  /// 0 when there is nothing to give back; 16 kHz (the usual cut of a
  /// 128 kbps file) while the song has not been analysed yet.
  static int _realceHzFor(Song? s) {
    final cut = s?.cutoffHz;
    if (cut == null) return 16000;
    return cut >= fullBandHz ? 0 : cut;
  }

  int get realceHz => _realceHzFor(_song);

  // ------------------------------------------------------------- changes

  /// The sound settings that each output keeps (see OutputProfiles).
  Map<String, dynamic> snapshot() => {
    'eqOn': enabled,
    'eqGains': gains,
    'eqPreset': preset,
    'realceOn': realceOn,
    'realceAmount': realceAmount,
    'spaceOn': spaceOn,
    'spaceAmount': spaceAmount,
  };

  /// Puts back what [snapshot] gave, all at once.
  Future<void> restore(Map<String, dynamic> p) async {
    final g = (p['eqGains'] as List?)
        ?.map((e) => (e as num).toDouble())
        .toList();
    if (g != null && g.length == bands.length) settings.eqGains = g;
    settings.eqEnabled = p['eqOn'] as bool? ?? false;
    settings.eqPreset = p['eqPreset'] as String? ?? 'Plano';
    settings.realceOn = p['realceOn'] as bool? ?? false;
    settings.realceAmount = (p['realceAmount'] as num?)?.toDouble() ?? 0.6;
    settings.spaceOn = p['spaceOn'] as bool? ?? false;
    settings.spaceAmount = (p['spaceAmount'] as num?)?.toDouble() ?? 0.5;
    notifyListeners();
    await _apply();
  }

  Future<void> init() async {
    if (realceOn || spaceOn || eqActive) await _apply();
  }

  Future<void> setEnabled(bool on) async {
    settings.eqEnabled = on;
    notifyListeners();
    await _apply();
  }

  Future<void> setGain(int band, double db) async {
    final g = List<double>.from(gains);
    g[band] = db.clamp(minDb, maxDb);
    settings.eqGains = g;
    settings.eqPreset = 'Personalizado';
    if (!enabled) settings.eqEnabled = true;
    notifyListeners();
    _scheduleApply();
  }

  Future<void> applyPreset(String name) async {
    final g = presets[name];
    if (g == null) return;
    settings.eqGains = List<double>.from(g);
    settings.eqPreset = name;
    settings.eqEnabled = name != 'Plano';
    notifyListeners();
    await _apply();
  }

  Future<void> setRealce(bool on) async {
    settings.realceOn = on;
    notifyListeners();
    await _apply();
  }

  void setRealceAmount(double v) {
    settings.realceAmount = v;
    notifyListeners();
    _scheduleApply();
  }

  Future<void> setSpace(bool on) async {
    settings.spaceOn = on;
    notifyListeners();
    await _apply();
  }

  void setSpaceAmount(double v) {
    settings.spaceAmount = v;
    notifyListeners();
    _scheduleApply();
  }

  Timer? _debounce;

  void _scheduleApply() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), _apply);
  }

  Future<void>? _applying;
  bool _again = false;

  /// Sends the current settings to every player (serialised: a burst of
  /// slider moves ends with the last value applied).
  Future<void> _apply() async {
    if (_applying != null) {
      _again = true;
      return _applying;
    }
    final c = Completer<void>();
    _applying = c.future;
    try {
      do {
        _again = false;
        if (Platform.isAndroid) {
          await _applyAndroid();
        } else {
          await _applyDesktop();
        }
        final applied = _boostPossible ? _boostDb : 0.0;
        if (applied != _appliedBoostDb) {
          _appliedBoostDb = applied;
          notifyListeners(); // the player sets its volume to match
        }
      } while (_again);
    } catch (e) {
      debugPrint('Sound settings failed: $e');
    } finally {
      _applying = null;
      c.complete();
    }
  }

  // -------------------------------------------------------- 360° filters

  SpaceData? _space;

  Future<SpaceData> _spaceData() async => _space ??= await SpaceData.load();

  /// The four 360° filters (LL, LR, RL, RR, one after the other) for
  /// [rate] and [amount], at the same loudness as the music without them.
  static Float32List mixSpace(SpaceRate r, double amount) {
    final a = 0.25 + 0.75 * amount; // rear speakers
    final b = 0.30 + 0.55 * amount; // room
    final w = [1.0, a, b, b * a];
    double quad(List<List<double>> g) {
      var e = 0.0;
      for (var i = 0; i < 4; i++) {
        for (var j = 0; j < 4; j++) {
          e += w[i] * g[i][j] * w[j];
        }
      }
      return e;
    }

    final energy = 0.5 * (quad(r.gramUncorrelated) + quad(r.gramCentre));
    final scale = 1 / sqrt(max(energy, 1e-9));
    final t = r.taps;
    final out = Float32List(4 * t);
    for (var k = 0; k < 4; k++) {
      final wk = w[k] * scale;
      for (var f = 0; f < 4; f++) {
        final src = (k * 4 + f) * t;
        final dst = f * t;
        for (var n = 0; n < t; n++) {
          out[dst + n] += wk * r.data[src + n];
        }
      }
    }
    return out;
  }

  // ------------------------------------------------------------- Android

  double? _sentAmount;
  Float32List? _ir44, _ir48;

  Future<void> _applyAndroid() async {
    Float32List? a, b;
    int taps44 = 0, taps48 = 0;
    if (spaceOn) {
      final d = await _spaceData();
      if (_sentAmount != spaceAmount || _ir44 == null) {
        _ir44 = mixSpace(d.rates[44100]!, spaceAmount);
        _ir48 = mixSpace(d.rates[48000]!, spaceAmount);
        _sentAmount = spaceAmount;
      }
      a = _ir44;
      b = _ir48;
      taps44 = d.rates[44100]!.taps;
      taps48 = d.rates[48000]!.taps;
    }
    await _channel.invokeMethod('update', {
      // The boost goes through the equalizer's preamp (before the limiter).
      'eq': eqActive || _boostDb > 0,
      'gains': eqActive ? gains : List.filled(5, 0.0),
      'preampDb': preampDb + _boostDb,
      'realce': realceOn ? realceAmount : 0.0,
      'realceHz': realceHz.toDouble(),
      'ir44': a,
      'ir48': b,
      'taps44': taps44,
      'taps48': taps48,
    });
  }

  // ------------------------------------------------------------- desktop

  final List<mk.Player> _mpv = [];

  /// Registers a libmpv player (desktop) and gives it the current chain.
  void attachMpv(mk.Player player) {
    _mpv.removeWhere(_isDisposed);
    _mpv.add(player);
    if (exclusive) unawaited(_setExclusive(player, true));
    unawaited(_setAf(player, _lastAf ?? _eqOnlyGraph()));
    if (_lastAf == null && (realceOn || spaceOn || eqActive || _boostDb > 0)) {
      unawaited(_apply());
    }
  }

  static bool _isDisposed(mk.Player p) {
    final np = p.platform;
    return np is mk.NativePlayer && np.disposed;
  }

  // ------------------------------------------------- exclusive mode (PC)

  /// Windows «Modo exclusivo»: the music goes to the sound card without
  /// Windows' mixer (no resampling, no system effects). Only one player can
  /// hold the card then, so there is no crossfade (see MusicHandler).
  bool get exclusive => Platform.isWindows && settings.exclusiveAudio;

  Future<void> setExclusive(bool on) async {
    settings.exclusiveAudio = on;
    notifyListeners();
    _mpv.removeWhere(_isDisposed);
    for (final p in List.of(_mpv)) {
      await _setExclusive(p, on, reload: true);
    }
  }

  Future<void> _setExclusive(
    mk.Player player,
    bool on, {
    bool reload = false,
  }) async {
    final np = player.platform;
    if (np is! mk.NativePlayer || np.disposed) return;
    try {
      await np.setProperty('audio-exclusive', on ? 'yes' : 'no');
      // Reopens the sound card with the new mode (it may be playing).
      if (reload) await np.command(['ao-reload']);
    } catch (e) {
      debugPrint('audio-exclusive (mpv) failed: $e');
    }
  }

  String? _lastAf;

  /// '' = this libmpv cannot run the full chain, null = not checked yet,
  /// otherwise the afir option set that works ('irnorm' or 'gtype').
  String? _mpvStyle;
  bool _soxr = false;
  bool _disabledAfterError = false;

  Future<void> _applyDesktop() async {
    final wantsFull = realceOn || spaceOn || eqActive || _boostDb > 0;
    if (_apple) _mpvStyle = '';
    if (wantsFull && _mpvStyle == null) {
      await _probe();
      notifyListeners();
    }
    String af;
    if (_mpvStyle == null || _mpvStyle == '' || _disabledAfterError) {
      af = _eqOnlyGraph();
    } else {
      String? ir;
      if (spaceOn) ir = await _spaceFile(spaceAmount);
      final g = buildGraph(
        eqGains: eqActive ? gains : null,
        preampDb: preampDb,
        boostDb: _boostDb,
        realce: realceOn ? realceAmount : 0,
        realceHz: realceHz,
        irPath: ir,
        afirStyle: _mpvStyle!,
        soxr: _soxr,
      );
      af = g == null ? '' : wrapGraph(g);
    }
    _lastAf = af;
    _mpv.removeWhere(_isDisposed);
    for (final p in List.of(_mpv)) {
      await _setAf(p, af);
    }
  }

  /// Plain equalizer, which works on every libmpv build (the one for Mac
  /// and iPhone has no volume filter: no preamp there).
  String _eqOnlyGraph() {
    if (!eqActive) return '';
    final parts = <String>[];
    if (preampDb != 0 && !_apple) {
      parts.add('volume=${preampDb.toStringAsFixed(2)}dB');
    }
    parts.addAll(_eqFilters(gains));
    return 'lavfi=[${parts.join(',')}]';
  }

  Future<void> _setAf(mk.Player player, String af) async {
    final np = player.platform;
    if (np is! mk.NativePlayer || np.disposed) return;
    try {
      await np.setProperty('af', af);
      if (_soxr && _mpvStyle != null && _mpvStyle != '') {
        await np.setProperty(
          'audio-swresample-o',
          'resampler=soxr,precision=28',
        );
      }
    } catch (e) {
      debugPrint('af (mpv) failed: $e');
    }
  }

  /// A song failed while the full chain was on (PC). Returns true if the
  /// chain was switched off for this session, so the song can be retried.
  bool playbackFailed() {
    if (Platform.isAndroid || _disabledAfterError) return false;
    final full = _lastAf != null && _lastAf != _eqOnlyGraph() && _lastAf != '';
    if (!full) return false;
    _disabledAfterError = true;
    unawaited(_apply());
    notifyListeners();
    return true;
  }

  static List<String> _eqFilters(List<double> g) {
    final parts = <String>[];
    for (var i = 0; i < bands.length; i++) {
      if (g[i].abs() < 0.05) continue;
      parts.add(
        'equalizer=f=${bands[i].round()}:t=o:w=${widths[i]}'
        ':g=${g[i].toStringAsFixed(1)}',
      );
    }
    return parts;
  }

  /// mpv's af value for a graph: length-prefixed, so nothing in it needs
  /// escaping for mpv itself.
  static String wrapGraph(String graph) =>
      'lavfi=graph=%${utf8.encode(graph).length}%$graph';

  /// The ffmpeg graph doing what SondaDsp does (null: nothing to do).
  static String? buildGraph({
    List<double>? eqGains,
    double preampDb = 0,
    double boostDb = 0,
    double realce = 0,
    int realceHz = 16000,
    String? irPath,
    String afirStyle = 'irnorm',
    bool soxr = true,
    double ceiling = limiterCeiling,
  }) {
    final eq = eqGains != null && eqGains.any((g) => g.abs() >= 0.05);
    final rx = realce > 0.001 && realceHz > 0;
    final space = irPath != null;
    final boost = boostDb > 0.01;
    if (!eq && !rx && !space && !boost) return null;
    final chain = <String>[
      'aformat=channel_layouts=stereo',
      // Everything after this runs at 48 kHz (the 360° filters' rate and
      // what PC sound cards use anyway), resampled at the best quality.
      soxr
          ? 'aresample=48000:resampler=soxr:precision=28'
          : 'aresample=48000:filter_size=64:phase_shift=12:cutoff=0.97',
    ];
    final pre = (eq ? preampDb : 0) + (boost ? boostDb : 0);
    if (pre.abs() > 0.01) chain.add('volume=${pre.toStringAsFixed(2)}dB');
    if (eq) chain.addAll(_eqFilters(eqGains));
    final g = StringBuffer('[in]${chain.join(',')}');
    if (rx) {
      final f2 = min(realceHz.toDouble(), 48000 * 0.45);
      final f1 = max(3000.0, f2 / 2);
      String shaper(int c) =>
          'st(0,4*val($c));ld(0)/(1+abs(ld(0)))+0.6*ld(0)*ld(0)/(1+ld(0)*ld(0))';
      final amount = (realce * realceGain).toStringAsFixed(3);
      g.write(
        ',asplit=2[rd][rw];'
        '[rw]highpass=f=${f1.round()}:p=2,highpass=f=${f1.round()}:p=2,'
        "aeval=exprs='${shaper(0)}|${shaper(1)}':c=same,"
        'highpass=f=${f2.round()}:p=2,highpass=f=${f2.round()}:p=2,'
        'highpass=f=${f2.round()}:p=2,volume=$amount[rx];'
        '[rd][rx]amix=inputs=2:normalize=0',
      );
    }
    if (space) {
      final opts = afirStyle == 'gtype' ? 'gtype=none' : 'irnorm=-1';
      g.write(
        ',pan=4.0|c0=c0|c1=c0|c2=c1|c3=c1[sq];'
        'amovie=filename=${ffEscapePath(irPath)}[ir];'
        '[sq][ir]afir=$opts,pan=stereo|c0=c0+c2|c1=c1+c3',
      );
    }
    g.write(',alimiter=limit=$ceiling:attack=1.5:release=80:level=0[out]');
    return g.toString();
  }

  /// A file path as a filter option value inside a filtergraph (two levels
  /// of ffmpeg escaping: the option, then the graph).
  static String ffEscapePath(String path) {
    final unix = path.replaceAll('\\', '/');
    final l1 = unix.replaceAllMapped(RegExp(r"[\\':]"), (m) => '\\${m[0]}');
    return l1.replaceAllMapped(RegExp(r"[\\'\[\],;]"), (m) => '\\${m[0]}');
  }

  /// The 360° filters for libmpv: a 4-channel float WAV at 48 kHz.
  Future<String> _spaceFile(double amount) async {
    final key = (amount * 20).round(); // 5 % steps
    final dir = Directory(
      p.join((await getApplicationSupportDirectory()).path, 'sound'),
    );
    await dir.create(recursive: true);
    final path = p.join(dir.path, 'space_v${SpaceData.version}_$key.wav');
    final f = File(path);
    if (!await f.exists()) {
      final d = await _spaceData();
      final ir = mixSpace(d.rates[48000]!, key / 20);
      final tmp = File('$path.tmp');
      await tmp.writeAsBytes(floatWav(ir, 4, 48000), flush: true);
      await tmp.rename(path);
    }
    return path;
  }

  /// [planar] holds [channels] blocks one after the other.
  static Uint8List floatWav(Float32List planar, int channels, int rate) {
    final frames = planar.length ~/ channels;
    final dataBytes = frames * channels * 4;
    final b = ByteData(44 + dataBytes);
    void tag(int o, String s) {
      for (var i = 0; i < 4; i++) {
        b.setUint8(o + i, s.codeUnitAt(i));
      }
    }

    tag(0, 'RIFF');
    b.setUint32(4, 36 + dataBytes, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    b.setUint32(16, 16, Endian.little);
    b.setUint16(20, 3, Endian.little); // IEEE float
    b.setUint16(22, channels, Endian.little);
    b.setUint32(24, rate, Endian.little);
    b.setUint32(28, rate * channels * 4, Endian.little);
    b.setUint16(32, channels * 4, Endian.little);
    b.setUint16(34, 32, Endian.little);
    tag(36, 'data');
    b.setUint32(40, dataBytes, Endian.little);
    var o = 44;
    for (var n = 0; n < frames; n++) {
      for (var c = 0; c < channels; c++) {
        b.setFloat32(o, planar[c * frames + n], Endian.little);
        o += 4;
      }
    }
    return b.buffer.asUint8List();
  }

  /// Decides whether Realce and the 360° can be offered on this PC, and
  /// which afir options and resampler this libmpv wants.
  Future<void> _probe() async {
    try {
      final r = await probeMpv(await _spaceFile(0.5));
      _mpvStyle = r?.style ?? '';
      _soxr = r?.soxr ?? false;
    } catch (e) {
      debugPrint('Sound probe failed: $e');
      _mpvStyle = '';
    }
  }

  /// Runs a fraction of a second of noise through the full chain with
  /// libmpv writing to a file, trying each afir option set and resampler.
  /// Returns the first that works, or null if this libmpv cannot run the
  /// chain. [irPath] is a 360° filter file (see [floatWav]).
  static Future<({String style, bool soxr})?> probeMpv(String irPath) async {
    final tmp = await Directory.systemTemp.createTemp('sonda_probe');
    try {
      final input = p.join(tmp.path, 'in.wav');
      final rnd = Random(1);
      final noise = Float32List(2 * 8820);
      for (var i = 0; i < noise.length; i++) {
        noise[i] = (rnd.nextDouble() - 0.5) * 0.2;
      }
      await File(input).writeAsBytes(floatWav(noise, 2, 44100));
      for (final soxr in [true, false]) {
        for (final style in ['irnorm', 'gtype']) {
          final graph = buildGraph(
            eqGains: const [3, 0, 0, 0, 2],
            preampDb: -1.5,
            realce: 0.5,
            realceHz: 16000,
            irPath: irPath,
            afirStyle: style,
            soxr: soxr,
          )!;
          final out = p.join(tmp.path, 'out_${style}_$soxr.wav');
          if (await runMpvToFile(input, out, wrapGraph(graph), soxr: soxr)) {
            return (style: style, soxr: soxr);
          }
        }
      }
      return null;
    } finally {
      unawaited(tmp.delete(recursive: true).catchError((_) => tmp));
    }
  }

  /// Plays [input] through [af] as fast as possible, writing the sound to
  /// [output] (a WAV). True if a sensible amount of sound came out.
  @visibleForTesting
  static Future<bool> runMpvToFile(
    String input,
    String output,
    String af, {
    required bool soxr,
  }) async {
    final player = mk.Player(
      configuration: const mk.PlayerConfiguration(vo: 'null', muted: true),
    );
    final np = player.platform as mk.NativePlayer;
    try {
      await tuneMpv(player);
      await np.setProperty('vid', 'no');
      await np.setProperty('ao', 'pcm');
      await np.setProperty('ao-pcm-file', output);
      await np.setProperty('ao-pcm-waveheader', 'yes');
      await np.setProperty('untimed', 'yes');
      await np.setProperty('mute', 'no');
      await np.setProperty('volume', '100');
      if (soxr) {
        await np.setProperty(
          'audio-swresample-o',
          'resampler=soxr,precision=28',
        );
      }
      await np.setProperty('af', af);
      final done = player.stream.completed.firstWhere((c) => c);
      final failed = player.stream.error.first;
      await player.open(mk.Media(input), play: true);
      await Future.any([done, failed]).timeout(const Duration(seconds: 8));
      // Give mpv a moment to close the file it wrote.
      await Future<void>.delayed(const Duration(milliseconds: 100));
    } catch (_) {
      // Timeout or error: judged by the output below.
    } finally {
      await player.dispose();
    }
    final f = File(output);
    // 0.2 s of stereo at 48 kHz is ~76 kB in any sample format mpv picks.
    return await f.exists() && await f.length() > 20000;
  }
}

/// The 360° components (assets/sound, made by tool/space/design_space.py),
/// one set per sample rate.
class SpaceData {
  SpaceData(this.rates);

  /// Bump when the filters in assets/sound change, so the WAV copies made
  /// for libmpv are written again.
  static const version = 1;
  final Map<int, SpaceRate> rates;

  static Future<SpaceData> load() async {
    final meta = jsonDecode(
      await rootBundle.loadString('assets/sound/space.json'),
    ) as Map<String, dynamic>;
    final taps = meta['taps'] as int;
    final rates = <int, SpaceRate>{};
    for (final e in (meta['rates'] as Map<String, dynamic>).entries) {
      final m = e.value as Map<String, dynamic>;
      final bytes = await rootBundle.load('assets/sound/${m['file']}');
      final data = Float32List(4 * 4 * taps);
      for (var i = 0; i < data.length; i++) {
        data[i] = bytes.getFloat32(i * 4, Endian.little);
      }
      List<List<double>> gram(String k) => [
        for (final row in m[k] as List)
          [for (final v in row as List) (v as num).toDouble()],
      ];
      rates[int.parse(e.key)] = SpaceRate(
        taps,
        data,
        gram('gramUncorrelated'),
        gram('gramCentre'),
      );
    }
    return SpaceData(rates);
  }
}

class SpaceRate {
  SpaceRate(this.taps, this.data, this.gramUncorrelated, this.gramCentre);
  final int taps;

  /// [component][filter][tap], components: front, rear, roomF, roomR.
  final Float32List data;
  final List<List<double>> gramUncorrelated;
  final List<List<double>> gramCentre;
}
