import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Rate of both parts of a split song: what the models work at.
const separationRate = 44100;

/// The voice's level every [stemStepSec], and what it tells.
class StemStats {
  StemStats({
    required this.frames,
    required this.voiceLevel,
    required this.voiceDb,
    required this.musicDb,
  });

  /// Length of both parts, in frames at [separationRate].
  final int frames;

  /// RMS of the voice (mono) in steps of [stemStepSec].
  final Float32List voiceLevel;

  /// How loud the voice is where it sings (dBFS, the 90th percentile of
  /// its steps), and the music overall (dBFS RMS).
  final double voiceDb, musicDb;

  double get seconds => frames / separationRate;

  /// 0..1: how much there is a voice singing at [sec] of the song: 1 near
  /// its usual level, 0 more than 30 dB below it.
  double activityAt(double sec) {
    final i = (sec / stemStepSec).floor();
    if (i < 0 || i >= voiceLevel.length) return 0;
    final db = 20 * log(voiceLevel[i] + 1e-9) / ln10;
    return ((db - (voiceDb - 30)) / 20).clamp(0.0, 1.0);
  }

  /// Share of the song (0..1) where the voice sings.
  double get singingShare {
    if (voiceLevel.isEmpty) return 0;
    var n = 0;
    for (var i = 0; i < voiceLevel.length; i++) {
      if (!_quiet(i)) n++;
    }
    return n / voiceLevel.length;
  }

  /// Hardly any voice: what came out as voice is far quieter than the
  /// music (an instrumental), or it sings very little.
  bool get littleVoice => voiceDb < musicDb - 14 || singingShare < 0.12;

  /// The first moment at or after [sec] (up to [within] seconds later)
  /// where the voice rests for at least [rest] seconds: a place to come in
  /// or go out without cutting a word. Null if it never rests there.
  double? nextRest(double sec, {double within = 8, double rest = 0.25}) {
    final need = max(1, (rest / stemStepSec).round());
    final start = max(0, (sec / stemStepSec).floor());
    final end = min(voiceLevel.length, ((sec + within) / stemStepSec).ceil());
    var run = 0;
    for (var i = start; i < end; i++) {
      run = _quiet(i) ? run + 1 : 0;
      if (run >= need) return (i - need + 1) * stemStepSec;
    }
    return null;
  }

  /// The last moment at or before [sec] (down to [within] seconds earlier)
  /// where a rest of [rest] seconds begins.
  double? previousRest(double sec, {double within = 8, double rest = 0.25}) {
    final need = max(1, (rest / stemStepSec).round());
    final start = min(voiceLevel.length - 1, (sec / stemStepSec).floor());
    final end = max(0, ((sec - within) / stemStepSec).floor());
    var run = 0;
    for (var i = start; i >= end; i--) {
      run = _quiet(i) ? run + 1 : 0;
      if (run >= need) return i * stemStepSec;
    }
    return null;
  }

  bool _quiet(int i) {
    final db = 20 * log(voiceLevel[i] + 1e-9) / ln10;
    return db < voiceDb - 24;
  }

  Map<String, dynamic> toJson() => {
    'frames': frames,
    'voiceDb': voiceDb,
    'musicDb': musicDb,
    'level': base64Encode(voiceLevel.buffer.asUint8List()),
  };

  static StemStats fromJson(Map<String, dynamic> j) => StemStats(
    frames: (j['frames'] as num).toInt(),
    voiceDb: (j['voiceDb'] as num).toDouble(),
    musicDb: (j['musicDb'] as num).toDouble(),
    voiceLevel: Float32List.view(
      Uint8List.fromList(base64Decode(j['level'] as String)).buffer,
    ),
  );
}

/// Step of [StemStats.voiceLevel].
const stemStepSec = 0.05;
