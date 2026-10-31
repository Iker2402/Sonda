import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:media_kit/media_kit.dart' as mk;

import 'settings_service.dart';

/// Five-band equalizer shared by every player the app creates.
///
///  - Android: the system `Equalizer` effect through just_audio
///    ([AndroidEqualizer], one per [AudioPlayer]). Its bands are decided by
///    the device, so our five gains are mapped to the nearest band.
///  - Windows/Linux: ffmpeg peaking filters inside libmpv (`af=lavfi=...`),
///    applied to each mpv player handed over by just_audio_media_kit.
class EqualizerService extends ChangeNotifier {
  EqualizerService(this.settings);

  final SettingsService settings;

  /// Centre frequency (Hz) of each band, low to high.
  static const bands = [60.0, 230.0, 910.0, 3600.0, 14000.0];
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

  final List<AndroidEqualizer> _android = [];
  final List<mk.Player> _mpv = [];

  bool get enabled => settings.eqEnabled;
  List<double> get gains => settings.eqGains;
  String get preset => settings.eqPreset;

  /// Creates the Android effect for a new [AudioPlayer] (null elsewhere),
  /// with the saved settings (applied once the player is ready).
  AudioPipeline? pipelineForNewPlayer() {
    if (!Platform.isAndroid) return null;
    final eq = AndroidEqualizer();
    _android.add(eq);
    _applyAndroid(eq);
    return AudioPipeline(androidAudioEffects: [eq]);
  }

  /// Forgets the effects of a player that is being thrown away.
  void releasePipeline(AudioPipeline? pipeline) {
    if (pipeline == null) return;
    _android.removeWhere(pipeline.androidAudioEffects.contains);
  }

  /// Registers a libmpv player (desktop) and applies the current settings.
  void attachMpv(mk.Player player) {
    _mpv.add(player);
    _applyMpv(player);
  }

  Future<void> setEnabled(bool on) async {
    settings.eqEnabled = on;
    await _applyAll();
    notifyListeners();
  }

  Future<void> setGain(int band, double db) async {
    final g = List<double>.from(gains);
    g[band] = db.clamp(minDb, maxDb);
    settings.eqGains = g;
    settings.eqPreset = 'Personalizado';
    if (!enabled) settings.eqEnabled = true;
    await _applyAll();
    notifyListeners();
  }

  Future<void> applyPreset(String name) async {
    final g = presets[name];
    if (g == null) return;
    settings.eqGains = List<double>.from(g);
    settings.eqPreset = name;
    settings.eqEnabled = name != 'Plano';
    await _applyAll();
    notifyListeners();
  }

  Future<void> _applyAll() async {
    for (final p in _mpv) {
      await _applyMpv(p);
    }
    for (final eq in _android) {
      await _applyAndroid(eq);
    }
  }

  Future<void> _applyMpv(mk.Player p) async {
    final np = p.platform;
    if (np is! mk.NativePlayer) return;
    try {
      await np.setProperty('af', mpvFilter(enabled ? gains : null));
    } catch (e) {
      debugPrint('EQ (mpv) failed: $e');
    }
  }

  /// ffmpeg filter chain for the given gains, or '' to remove all filters.
  static String mpvFilter(List<double>? g) {
    if (g == null || g.every((v) => v.abs() < 0.05)) return '';
    final parts = <String>[];
    for (var i = 0; i < bands.length; i++) {
      if (g[i].abs() < 0.05) continue;
      final f = bands[i].round();
      final w = i == 0 || i == bands.length - 1 ? 1.0 : 1.2;
      parts.add('equalizer=f=$f:t=o:w=$w:g=${g[i].toStringAsFixed(1)}');
    }
    return 'lavfi=[${parts.join(',')}]';
  }

  Future<void> _applyAndroid(AndroidEqualizer eq) async {
    try {
      await eq.setEnabled(enabled);
      if (!enabled) return;
      final params = await eq.parameters;
      for (final b in params.bands) {
        final db = gainAt(
          b.centerFrequency,
          gains,
        ).clamp(params.minDecibels, params.maxDecibels);
        await b.setGain(db);
      }
    } catch (e) {
      debugPrint('EQ (android) failed: $e');
    }
  }

  /// Gain for an arbitrary frequency, interpolated (in log-frequency)
  /// between our five bands.
  static double gainAt(double hz, List<double> g) {
    if (hz <= bands.first) return g.first;
    if (hz >= bands.last) return g.last;
    for (var i = 0; i < bands.length - 1; i++) {
      if (hz >= bands[i] && hz <= bands[i + 1]) {
        final t =
            (_log(hz) - _log(bands[i])) / (_log(bands[i + 1]) - _log(bands[i]));
        return g[i] + (g[i + 1] - g[i]) * t;
      }
    }
    return 0;
  }

  static double _log(double v) => log(v);
}
